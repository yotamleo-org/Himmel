// The Status page's feed: one read-only pass over the state database (I6: never opens the database for writing).
// The database is opened through scripts/state/db.mjs openReader (readOnly + query_only), and its path comes from
// resolveRoot, so the containment rules of the state store apply here too.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { openReader, resolveRoot } from "../state/db.mjs";

export type Db = { prepare(sql: string): { all(...p: unknown[]): any[]; get(...p: unknown[]): any }; exec(sql: string): void; close(): void };
export type SourceState = "ok" | "absent" | "disabled" | "error";

const UI = JSON.parse(readFileSync(join(import.meta.dir, "public", "ui-names.json"), "utf8")) as {
  steps: { internal: string; ui: string }[]; words: { internal: string; ui: string; note: string }[];
};
export const uiStep = (internal: string) => UI.steps.find((s) => s.internal === internal)?.ui ?? internal;
const word = (internal: string) => UI.words.find((w) => w.internal === internal)?.ui ?? internal;

type FlowRow = [stage: string, label: string, subs: [id: string, internal: string][], gate: string, gateWhy: string];
const UNREPORTED = new Set(["built/ready"]);
const FLOW: FlowRow[] = [
  ["todo", "Not started", [["notstarted", "Not started"], ["chief", "With the chief"], ["waits", "Behind another change"]], "Design signed off",
    "The design passed its reviewer (critic) rounds and is signed. The ticket has a place in the version and nothing blocks it."],
  ["agent", "Agent building", [["building", "Agent building"], ["idle", "Idle"], ["parked", "Parked"]], "Tests pass",
    "The change and its tests are written and pass on the agent’s own machine."],
  ["built", "Built, no PR", [["ready", "Cleared to push"]], "Agent review passed",
    "Other agents reviewed it, every finding is answered, the proof is recorded and the pre-push checks pass. Only then can a pull request open."],
  ["review", "In review", [["open", "Waiting for review"], ["draft", "Draft pull request"]], "Review approved", "The review is approved and every comment is closed."],
  ["go", "Waiting for go", [["slot", "Waiting for a test slot"], ["queued", "Waiting for go"], ["flight", "Merging now"]], "Go signed",
    "The chief’s checklist passes and the go is signed for this exact change. Nothing merges without it."],
  ["done", "Merged", [["merged", "Merged"]], "Promise shown true", "The proof run is recorded and the version’s sentence is shown true."],
];
const BASE: [string, string[]][] = [["To do", ["todo"]], ["In progress, no PR", ["agent", "built"]], ["In progress, PR open", ["review", "go"]], ["Done", ["done"]]];
const MAIN_LINE = ["todo", "agent", "review", "go", "done"];
const OPERATOR_HOLDS = new Set(["operator", "gate", "unspecified", "date"]);
const STALE_MS = 3_600_000;

type Row = Record<string, any>;
const safe = <T>(fn: () => T, d: T): T => { try { return fn(); } catch { return d; } };

export function stepOf(t: Row, pr: Row | undefined, holds: Row[], mq: string | undefined, partial = false): [string, string] {
  if (t.state === "wrapped" || (pr?.gh_state === "merged" && !partial)) return ["done", "merged"];
  if (mq === "intent") return ["go", "slot"];
  if (mq === "in_flight") return ["go", "flight"];
  if (mq === "unknown") return ["go", "queued"];
  if (pr?.gh_state === "open") return pr.is_draft ? ["review", "draft"] : ["review", "open"];
  if (holds.length) return ["todo", holds.some((h) => OPERATOR_HOLDS.has(h.kind)) ? "chief" : "waits"];
  if (t.state === "live") return ["agent", "building"];
  if (t.state === "idle") return ["agent", "idle"];
  if (t.state === "parked" || t.state === "IDLE-HELD") return ["agent", "parked"];
  if (pr?.gh_state === "merged") return ["agent", "idle"];
  return ["todo", "notstarted"];
}

function emptyModel(now: number, source: { state: SourceState; reason?: string }) {
  const stages = FLOW.map(([id, label, subs, gate, gateWhy]) => ({
    id, label, count: 0, reported: subs.some(([sid]) => !UNREPORTED.has(`${id}/${sid}`)), gate, gateWhy, mainLine: MAIN_LINE.includes(id),
    subs: subs.map(([sid, internal]) => ({ id: `${id}/${sid}`, internal, label: uiStep(internal), count: 0, keys: [] as string[], reported: !UNREPORTED.has(`${id}/${sid}`) })),
  }));
  return {
    generatedAt: new Date(now).toISOString(), source: { ...source, lastIngest: null as Row | null, stale: false },
    uiNames: UI,
    words: { agent: word("worker, builder"), station: word("station"), enforced: word("held by code"), written: word("only written"), slice: word("slice") },
    counts: { total: 0, open: 0, moving: 0, openPrs: 0, activeHolds: 0 },
    breakdown: { base: BASE.map(([label, ids]) => ({ label, stages: ids, count: 0 })), stages, byDoc: [] as Row[] },
    tickets: [] as Row[],
    live: { active: [] as Row[], prs: [] as Row[], holds: [] as Row[], ingest: null as Row | null },
    waves: { waves: [] as Row[], tracks: [] as Row[], mergeQueue: { inFlight: 0, intent: 0, unknown: 0, entries: [] as Row[] } },
    workflow: { modes: ["chain", "main", "step"], stages, mainLine: MAIN_LINE },
    needs: { count: 0, items: [] as Row[] },
  };
}
export type StatusModel = ReturnType<typeof emptyModel>;

export function buildModel(db: Db, now: number): StatusModel {
  const must = (sql: string): Row[] => db.prepare(sql).all().map((r) => ({ ...r }));
  const all = (sql: string, ...p: unknown[]): Row[] => safe(() => db.prepare(sql).all(...p).map((r) => ({ ...r })), []);
  db.exec("BEGIN");
  try {
    return buildIn(db, now, must, all);
  } finally {
    safe(() => db.exec("ROLLBACK"), undefined);
  }
}

function buildIn(db: Db, now: number, must: (sql: string) => Row[], all: (sql: string, ...p: unknown[]) => Row[]): StatusModel {
  const meta = Object.fromEntries(all("SELECT key, value FROM meta").map((r) => [r.key, r.value]));
  const on = meta.enabled === "1";
  const m = emptyModel(now, { state: on ? "ok" : "disabled", reason: on ? undefined : "the state database is switched off, so this is the last recorded data" });

  const run = all("SELECT run, started, ended, kind, outcome, inputs_complete FROM ingest_runs WHERE outcome = 'complete' AND ended IS NOT NULL ORDER BY ended DESC LIMIT 1")[0];
  if (run) {
    const at = Date.parse(run.ended);
    m.source.lastIngest = { ...run, ageMs: Number.isFinite(at) ? Math.max(0, now - at) : null };
    m.source.stale = !Number.isFinite(at) || now - at > STALE_MS;
    m.live.ingest = m.source.lastIngest;
  } else {
    m.source.stale = true;
  }

  const tickets = must("SELECT key, leg, doc, state, raw_state, malformed, record_present FROM tickets ORDER BY key");
  const prs = must("SELECT repo, number, branch, ticket, author, head, gh_state, is_draft, is_fork, created_at, slice FROM prs ORDER BY repo, number");
  const holdsOpen = must("SELECT ticket, kind, on_key, thread, reason, owner, set_at, until_date, review_by FROM ticket_holds WHERE released_event IS NULL ORDER BY ticket, set_at");
  const register = all("SELECT slug, name, kind, ticket, label, doc, source, pr, granted_at, grantor FROM holds ORDER BY slug, name");
  const slices = all("SELECT ticket, state, count(*) n FROM slices GROUP BY ticket, state");
  const mq = all("SELECT repo, base, pr, head, state, domain FROM merge_queue WHERE state IN ('intent','in_flight','unknown') ORDER BY repo, pr");
  const partial = all("SELECT ticket, repo, number, slice, remaining FROM v_partial_merges");
  const unowned = all("SELECT doc, repo, number, branch, ticket, is_draft FROM v_unowned_open_prs ORDER BY repo, number");
  const docs = all("SELECT doc, repo, state FROM queue_docs ORDER BY doc");
  const queueHolds = all("SELECT doc, name FROM queue_holds ORDER BY doc, name");
  const tracks = all("SELECT id, title, meaning, scope, floor_pct, priority, merge, embargo, focus_until, generation FROM tracks ORDER BY priority, id");

  const expired = (h: Row) => typeof h.review_by === "string" && Date.parse(h.review_by) <= now;
  const openPr = new Map<string, Row>(), mergedPr = new Map<string, Row>();
  for (const p of prs) {
    if (!p.ticket) continue;
    if (p.gh_state === "open" && !openPr.has(p.ticket)) openPr.set(p.ticket, p);
    if (p.gh_state === "merged") mergedPr.set(p.ticket, p);
  }
  const holdsOf = new Map<string, Row[]>();
  const addHold = (k: string, h: Row) => holdsOf.set(k, [...(holdsOf.get(k) ?? []), h]);
  for (const h of holdsOpen) addHold(h.ticket, { ...h, expired: expired(h), how: m.words.written });
  for (const r of register) if (r.ticket) addHold(r.ticket, { ticket: r.ticket, kind: `register ${r.kind}`, reason: r.label ?? r.name, owner: r.grantor ?? r.source ?? "", expired: false, how: m.words.enforced });
  const mqOf = new Map<string, string>();
  for (const e of mq) for (const p of prs) if (p.repo === e.repo && p.number === e.pr && p.ticket) mqOf.set(p.ticket, e.state);
  const sliceOf = new Map<string, Row>();
  for (const s of slices) sliceOf.set(s.ticket, { ...(sliceOf.get(s.ticket) ?? { open: 0, merged: 0, dropped: 0 }), [s.state]: s.n });

  const unfinished = new Set([...partial.map((p) => p.ticket), ...slices.filter((x) => x.state === "open").map((x) => x.ticket)]);
  const seen = new Set(tickets.map((t) => t.key));
  const extra = [...openPr.keys(), ...mergedPr.keys()].filter((k) => !seen.has(k) && seen.add(k))
    .map((key) => ({ key, leg: null, doc: null, state: "none", raw_state: null, malformed: 0, record_present: 0 }));
  const sub = new Map(m.breakdown.stages.flatMap((s) => s.subs.map((x) => [x.id, x] as const)));
  const stageOf = new Map(m.breakdown.stages.map((s) => [s.id, s]));
  for (const t of [...tickets, ...extra]) {
    const pr = openPr.get(t.key) ?? mergedPr.get(t.key), holds = holdsOf.get(t.key) ?? [];
    const [stage, step] = stepOf(t, pr, holds, mqOf.get(t.key), unfinished.has(t.key));
    const node = sub.get(`${stage}/${step}`)!;
    node.count++; node.keys.push(t.key); stageOf.get(stage)!.count++;
    m.tickets.push({ key: t.key, leg: t.leg, doc: t.doc, state: t.state, malformed: !!t.malformed, stage, stageLabel: stageOf.get(stage)!.label, step: node.id, stepLabel: node.label,
      pr: pr ? { repo: pr.repo, number: pr.number, draft: !!pr.is_draft, state: pr.gh_state } : null, holds, subtasks: sliceOf.get(t.key) ?? null });
  }
  const done = stageOf.get("done")!.count, todo = stageOf.get("todo")!.count;
  m.counts = { total: m.tickets.length, open: m.tickets.length - done, moving: m.tickets.length - done - todo, openPrs: prs.filter((p) => p.gh_state === "open").length, activeHolds: holdsOpen.length };
  for (const b of m.breakdown.base) b.count = b.stages.reduce((n, s) => n + stageOf.get(s)!.count, 0);

  const byDoc = new Map<string, Row>();
  for (const t of m.tickets) {
    const d = byDoc.get(t.doc ?? "") ?? { doc: t.doc ?? "", tickets: 0, done: 0 };
    d.tickets++; if (t.stage === "done") d.done++;
    byDoc.set(t.doc ?? "", d);
  }
  m.breakdown.byDoc = [...byDoc.values()];

  m.live.active = m.tickets.filter((t) => t.step === "agent/building" || ["built", "review", "go"].includes(t.stage)).map((t) => ({ ...t, role: m.words.agent }));
  m.live.prs = prs.filter((p) => p.gh_state === "open").map((p) => ({ ...p, is_draft: !!p.is_draft, is_fork: !!p.is_fork }));
  m.live.holds = [...holdsOf.values()].flat();

  const mqCount = (s: string) => mq.filter((e) => e.state === s).length;
  m.waves.mergeQueue = { inFlight: mqCount("in_flight"), intent: mqCount("intent"), unknown: mqCount("unknown"), entries: mq };
  m.waves.tracks = tracks.map((t) => ({ ...t, embargo: !!t.embargo, blocked: t.merge === "hold" || !!t.embargo }));
  m.waves.waves = docs.map((d, i) => {
    const mine = m.tickets.filter((t) => t.doc === d.doc), held = queueHolds.filter((q) => q.doc === d.doc).map((q) => q.name);
    const n = (s: string) => mine.filter((t) => t.stage === s).length;
    return { order: i + 1, doc: d.doc, repo: d.repo, state: d.state, total: mine.length, done: n("done"), inFlight: mine.length - n("done") - n("todo"),
      held, blocked: held.length > 0, tickets: mine.map((t) => ({ key: t.key, step: t.stepLabel })) };
  });

  const items: Row[] = [
    ...[...new Map(unowned.map((p) => [p.repo + "#" + p.number, p])).values()].map((p) => ({ kind: "unowned-pr", label: `Pull request ${p.repo}#${p.number} has no ${m.words.agent}`, ref: `${p.repo}#${p.number}` })),
    ...holdsOpen.filter(expired).map((h) => ({ kind: "expired-hold", label: `${h.ticket}: hold review was due ${h.review_by}`, ref: h.ticket })),
    ...m.tickets.filter((t) => t.stage !== "done" && t.holds.some((h: Row) => OPERATOR_HOLDS.has(h.kind))).map((t) => ({ kind: "chief-decision", label: `${t.key}: ${uiStep("With the chief")}`, ref: t.key })),
    ...partial.map((p) => ({ kind: "owed-proof", label: `${p.ticket}: merged in part, ${p.remaining ?? "proof owed"}`, ref: p.ticket })),
    ...m.tickets.filter((t) => t.malformed).map((t) => ({ kind: "malformed", label: `${t.key}: its record is malformed`, ref: t.key })),
  ];
  m.needs = { count: items.length, items };
  return m;
}

export function readStatus(now: number, dbPath?: string): StatusModel {
  let db: Db | null = null;
  try {
    db = openReader(dbPath ?? resolveRoot().dbPath) as Db;
    return buildModel(db, now);
  } catch (e: any) {
    const absent = e?.code === "bad-call" && /no database/.test(String(e.message));
    return emptyModel(now, absent ? { state: "absent", reason: "no state database exists on this machine yet" } : { state: "error", reason: String(e?.message ?? e).slice(0, 300) });
  } finally {
    safe(() => db?.close(), undefined);
  }
}
